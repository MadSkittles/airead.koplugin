--[[--
Category / ranking book list of the App-style UI (secondary page): numbered rows,
6 per page, with cover, title, author and 推荐值. Books are fetched 20 at a time
(maxIndex paging) when the reader pages past what is loaded. Subclasses (书城搜索) override
fetch(last_index, callback) and header(inner), and set numbered = false.

Sizes from the closed-source video (1.0.0): rows 172 px apart without rules, a 36 px
number, a 105x151 px cover in a light frame (placeholder: 27 px bold title), a 32 px
bold title on up to two lines, the author (28 px) and a bold 推荐值 (26 px).
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local LeftContainer = require("ui/widget/container/leftcontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local I18n = require("airead.lib.i18n")
local StoreModel = require("airead.lib.app.store_model")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")
local B = require("airead.ui.app.book_widgets")
local T = require("ffi/util").template

local function _(text) return I18n.tr(text) end
local px = Theme.px
local PER_PAGE = 6
local ROW_H = Theme.ref(172)
local INDEX_W = Theme.ref(46)
local COVER_W, COVER_H = Theme.ref(105), Theme.ref(151)
local TEXT_GAP = Theme.ref(21)
local TITLE_SIZE = Theme.ref(32)
local PLACEHOLDER = { color = Theme.light, bold = true, line_height = 0.185, pad_x = Theme.ref(8),
    pad_top = Theme.ref(11) }

local CategoryPage = {}
CategoryPage.__index = CategoryPage

-- entry = { id, title, total }; is_ranking selects the "TOP n / 榜单" title style.
function CategoryPage:new(host, entry, is_ranking)
    return setmetatable({
        host = host, entry = entry, is_ranking = is_ranking,
        items = {}, has_more = true, last_index = 0, page = 1, loading = false,
    }, self)
end

function CategoryPage:onShow(shell)
    self.shell = shell
    if #self.items == 0 and not self.loading then
        UIManager:nextTick(function() self:loadMore() end)
    end
end

function CategoryPage:loadMore()
    if self.loading or not self.has_more then return end
    self.loading = true
    self.failed = nil
    self:fetch(self.last_index, function(result, err)
        self.loading = false
        if result then
            for _i, item in ipairs(result.items) do self.items[#self.items + 1] = item end
            self.has_more = result.has_more and #result.items > 0
            self.last_index = result.last_index
        else
            self.failed = err or true
        end
        if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
    end)
end

--- One batch of books after `last_index`: callback({ items, has_more, last_index }) or (nil, err).
function CategoryPage:fetch(last_index, callback)
    self.host:loadAppCategoryBooks(self.entry.id, last_index, callback)
end

function CategoryPage:pageCount()
    local loaded = math.max(1, math.ceil(#self.items / PER_PAGE))
    -- One page beyond the loaded books while more can be fetched; turning to it loads more.
    return loaded + ((self.has_more and #self.items > 0) and 1 or 0)
end

function CategoryPage:setPage(page)
    self.page = page
    if page * PER_PAGE > #self.items and self.has_more then
        UIManager:nextTick(function() self:loadMore() end)
    end
end

function CategoryPage:titleText()
    if self.is_ranking then
        local total = self.entry.total or #self.items
        return T(_("TOP %1 / %2"), total, self.entry.title)
    end
    return self.entry.title
end

-- 榜单: big title on the left over a rule. 分类: centred page title over 「搜索 文学 的书籍」
-- (closed-source 1.0.0 frame: the bar's top 155 px from the top, the rows from 260 px).
function CategoryPage:header(inner)
    if not self.is_ranking then
        local group = VerticalGroup:new{ align = "left", W.vspace(Theme.ref(10)) }
        if StoreModel.category_search(self.entry.id) then
            group[#group + 1] = W.pageTitle(inner, self:titleText(), Theme.ref(145))
            group[#group + 1] = W.searchBar(inner, T(_("Search %1 books"), self:titleText()), function()
                self.host:showAppCategorySearch(self.entry)
            end)
            group[#group + 1] = W.vspace(Theme.ref(33))
        else
            group[#group + 1] = W.pageTitle(inner, self:titleText(), Theme.ref(160))
        end
        return group
    end
    return VerticalGroup:new{
        align = "left",
        W.vspace(Theme.ref(52)),
        W.text(self:titleText(), Theme.font_title, { bold = true, max_width = inner }),
        W.vspace(Theme.ref(11)),
        W.hline(inner, Theme.light),
        W.vspace(Theme.ref(36)),
    }
end

-- Bold title on at most two lines.
local function title_box(text, width)
    local face = Theme.face(TITLE_SIZE)
    local box = TextBoxWidget:new{ text = text or "", face = face, bold = true, width = width, line_height = 0.25 }
    local two_lines = 2 * box.line_height_px
    if box:getSize().h > two_lines then
        box:free()
        box = TextBoxWidget:new{ text = text or "", face = face, bold = true, width = width, line_height = 0.25,
            height = two_lines, height_overflow_show_ellipsis = true }
    end
    return box
end

function CategoryPage:render(width, height)
    local inner = width - 2 * px(Theme.margin)
    local header = self:header(inner)
    local row_h = math.min(px(ROW_H), math.floor((height - header:getSize().h) / PER_PAGE))
    -- Slice by page without clamping: the page after the loaded books shows "加载中…".
    local page = math.max(1, self.page)
    local slice = {}
    for index = (page - 1) * PER_PAGE + 1, math.min(#self.items, page * PER_PAGE) do
        slice[#slice + 1] = self.items[index]
    end
    local body = VerticalGroup:new{ align = "left", header }
    local cover_h = math.min(row_h - px(Theme.ref(21)), px(COVER_H))
    local cover_w = math.floor(cover_h * COVER_W / COVER_H + 0.5)
    local index_w = self.numbered == false and 0 or px(INDEX_W)
    local text_w = inner - index_w - cover_w - px(TEXT_GAP)
    for k, item in ipairs(slice) do
        local index = (page - 1) * PER_PAGE + k
        local texts = VerticalGroup:new{
            align = "left",
            title_box(item.title, text_w),
            W.vspace(Theme.ref(5)),
            W.text(item.author, Theme.ref(28), { max_width = text_w }),
        }
        if item.rating then
            texts[#texts + 1] = W.vspace(Theme.ref(5))
            texts[#texts + 1] = W.text(T(_("Recommended %1"), item.rating), Theme.ref(26), { bold = true })
        end
        local cover = B.framedCover(self.host:appCoverPath(item), cover_w, cover_h, item.title, Theme.ref(27),
            PLACEHOLDER)
        local row = HorizontalGroup:new{ align = "center" }
        if index_w > 0 then
            row[#row + 1] = LeftContainer:new{ dimen = Geom:new{ w = index_w, h = row_h },
                W.text(tostring(index), Theme.ref(36)) }
        end
        row[#row + 1] = cover
        row[#row + 1] = W.hspace(TEXT_GAP)
        row[#row + 1] = LeftContainer:new{ dimen = Geom:new{ w = text_w, h = row_h }, texts }
        body[#body + 1] = W.tappable(row, function() self.host:appOpenBook(item) end)
    end
    if #slice == 0 then
        local message = self.loading and _("Loading…") or self.failed and _("Could not load the list. Go back and try again.")
            or _("No books")
        body[#body + 1] = CenterContainer:new{
            dimen = Geom:new{ w = inner, h = px(160) },
            W.text(message, Theme.font_body, { color = Theme.gray, max_width = inner }),
        }
    end
    self.host:loadAppCovers(slice, function()
        if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
    end)
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return CategoryPage
