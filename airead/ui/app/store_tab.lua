--[[--
Bookstore tab (书城) of the App-style UI: search bar, "最近阅读" cover row and
"猜你喜欢" (official /book/recommend) in two columns with a "换一批" button.
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local StoreModel = require("airead.lib.app.store_model")
local I18n = require("airead.lib.i18n")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")
local B = require("airead.ui.app.book_widgets")
local T = require("ffi/util").template

local function _(text) return I18n.tr(text) end
local px = Theme.px
local BATCH = 6

local StoreTab = {}
StoreTab.__index = StoreTab

function StoreTab:new(host)
    return setmetatable({ host = host, page = 1, offset = 0, recs = nil, loading = false, failed = nil }, self)
end

function StoreTab:onShow(shell)
    self.shell = shell
    if not self.recs and not self.loading then self:loadRecommendations(false) end
    if not self.tree and not self.tree_loading then
        self.tree_loading = true
        UIManager:nextTick(function()
            self.host:loadAppStoreCategories(function(tree)
                self.tree_loading = false
                self.tree = tree
                if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
            end)
        end)
    end
end

-- Page 1: home; page 2: rankings; pages 3+: categories (two columns).
function StoreTab:pageCount() return self.page_count or 1 end
function StoreTab:setPage(page) self.page = page end

local LIST_ROW_H = 64

function StoreTab:categoriesPerPage(height)
    local header_h = px(16) + Theme.face(Theme.font_section).size * 2 + px(26)
    local rows = math.max(1, math.floor((height - header_h) / (px(LIST_ROW_H) + math.max(1, px(1)))))
    return rows * 2, rows
end

function StoreTab:updatePageCount(height)
    local categories = self.tree and #self.tree.categories or 0
    local per_page = self:categoriesPerPage(height)
    self.page_count = self.tree and (2 + math.max(1, math.ceil(categories / per_page))) or 1
    self.page = math.min(self.page, self.page_count)
end

function StoreTab:render(width, height)
    self:updatePageCount(height)
    if self.page == 2 then return self:renderRankings(width, height) end
    if self.page >= 3 then return self:renderCategories(width, height) end
    return self:renderHome(width, height)
end

function StoreTab:renderRankings(width, _height)
    local inner = width - 2 * px(Theme.margin)
    local body = VerticalGroup:new{ align = "left", W.vspace(16), W.sectionTitle(inner, _("Rankings")) }
    for _i, ranking in ipairs(self.tree.rankings) do
        body[#body + 1] = W.listRow(inner, ranking.title,
            ranking.total and T(_("TOP %1"), ranking.total) or nil,
            function() self.host:openAppCategory(ranking, true) end, { height = LIST_ROW_H })
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

function StoreTab:renderCategories(width, height)
    local inner = width - 2 * px(Theme.margin)
    local per_page, rows = self:categoriesPerPage(height)
    local first = (self.page - 3) * per_page + 1
    local col_w = math.floor((inner - px(24)) / 2)
    local body = VerticalGroup:new{ align = "left", W.vspace(16), W.sectionTitle(inner, _("Store categories")) }
    for row = 0, rows - 1 do
        local line = HorizontalGroup:new{ align = "top" }
        for col = 0, 1 do
            local category = self.tree.categories[first + row * 2 + col]
            if category then
                if col == 1 then line[#line + 1] = HorizontalSpan:new{ width = px(24) } end
                local subtitle = category.sub and T(_("%1 sub-categories"), #category.sub)
                    or category.total and T(_("%1 books"), category.total) or nil
                line[#line + 1] = W.listRow(col_w, category.title, subtitle,
                    function() self.host:openAppCategory(category, false) end, { height = LIST_ROW_H })
            end
        end
        if #line > 0 then body[#body + 1] = line end
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

function StoreTab:loadRecommendations(next_batch)
    if self.loading then return end
    local offset = self.offset
    if next_batch then offset = StoreModel.next_offset(self.offset, BATCH, self.recs and #self.recs or 0) end
    self.loading = true
    self.host:loadAppRecommendations(offset, BATCH, function(list, err)
        self.loading = false
        if list and #list == 0 and offset ~= 0 then
            -- Exhausted: start over from the first batch next time.
            self.offset = 0
        elseif list then
            self.offset, self.recs, self.failed = offset, list, nil
        else
            self.failed = err or true
        end
        if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
    end)
end

function StoreTab:renderHome(width, height)
    local host = self.host
    local inner = width - 2 * px(Theme.margin)
    -- Sizes measured on the closed-source store screenshot.
    local gap = px(Theme.ref(31))
    local body = VerticalGroup:new{ align = "left", W.vspace(5) }
    body[#body + 1] = W.searchBar(inner, nil, function() host:showAppSearch() end, { placeholder = _("Search") })
    body[#body + 1] = W.vspace(Theme.ref(28))

    local covers_wanted = {}
    local per_row = inner >= px(450) and 5 or 4
    local recent = StoreModel.recent(host:getAppShelfSnapshot().books, per_row)
    if #recent > 0 then
        body[#body + 1] = W.sectionTitle(inner, _("Recently read"))
        local cw = math.floor((inner - (per_row - 1) * gap) / per_row)
        local ch = math.floor(cw * 1.44 + 0.5)
        local row = HorizontalGroup:new{ align = "top" }
        for index, book in ipairs(recent) do
            if index > 1 then row[#row + 1] = HorizontalSpan:new{ width = gap } end
            local cover = B.framedCover(host:appCoverPath(book), cw, ch, book.title)
            -- Books being read open for reading; a long press shows the details page.
            row[#row + 1] = W.tappable(cover, function() host:appReadBook(book) end,
                function() host:appOpenBook(book) end)
            covers_wanted[#covers_wanted + 1] = book
        end
        body[#body + 1] = row
        body[#body + 1] = W.vspace(Theme.ref(23))
    end

    body[#body + 1] = W.sectionTitle(inner, _("Guess you like"),
        W.pillButton(_("Another batch"), function() self:loadRecommendations(true) end, {
            icon = "refresh", icon_size = 26, icon_gap = Theme.ref(12), pad_left = Theme.ref(14),
            height = 40, width = px(Theme.ref(196)), size = Theme.ref(32),
        }), { padding = Theme.ref(29), after = Theme.ref(34) })
    if self.recs and #self.recs > 0 then
        local col_gap = px(Theme.ref(28))
        local col_w = math.floor((inner - col_gap) / 2)
        local cover_w, cover_h = px(Theme.ref(114)), px(Theme.ref(166))
        for index = 1, #self.recs, 2 do
            local row = HorizontalGroup:new{ align = "top" }
            for offset = 0, 1 do
                local book = self.recs[index + offset]
                if book then
                    if offset == 1 then row[#row + 1] = HorizontalSpan:new{ width = col_gap } end
                    row[#row + 1] = B.bookRow{
                        title = book.title, author = book.author,
                        cover_path = host:appCoverPath(book),
                        width = col_w, cover_width = cover_w, cover_height = cover_h,
                        callback = function() host:appOpenBook(book) end,
                    }
                    covers_wanted[#covers_wanted + 1] = book
                end
            end
            body[#body + 1] = row
            body[#body + 1] = W.vspace(Theme.ref(48))
        end
    else
        local message = self.loading and _("Loading…")
            or self.failed and _("Could not load recommendations. Tap 换一批 to retry.")
            or _("No recommendations yet")
        body[#body + 1] = CenterContainer:new{
            dimen = Geom:new{ w = inner, h = px(120) },
            W.text(message, Theme.font_body, { color = Theme.gray, max_width = inner }),
        }
    end
    host:loadAppCovers(covers_wanted, function()
        if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
    end)
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return StoreTab
