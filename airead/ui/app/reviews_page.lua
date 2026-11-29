--[[--
书评 (closed-source style, 1.0.0 video): "书评" with the 全部 / 推荐 / 一般 / 不行 filters (the
active one black), then three reviews per page: avatar, name, date, two lines of the review,
💬 and ♡ counts, a rule. Tap a review for its full text; ↻ in the bottom bar reloads.

host: loadAppBookReviews(book_id, list_type, callback(result | nil, err)) -- result: the
      airead.lib.book_reviews list; showBookReviewDetail(book, review)
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local LeftContainer = require("ui/widget/container/leftcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local VerticalGroup = require("ui/widget/verticalgroup")
local BookReviews = require("airead.lib.book_reviews")
local PluginUtil = require("airead.lib.plugin_util")
local ThoughtsModel = require("airead.lib.app.thoughts_model")
local Theme = require("airead.ui.app.theme")
local TW = require("airead.ui.app.thought_widgets")
local W = require("airead.ui.app.widgets")

local _ = PluginUtil.tr
local px = Theme.px

-- Gateway /review/list reviewListType per filter.
local FILTERS = {
    { key = "all", list_type = 0, label = "All" },
    { key = "good", list_type = 1, label = "Recommend" },
    { key = "fair", list_type = 4, label = "Average" },
    { key = "poor", list_type = 2, label = "Poor" },
}
local PER_PAGE = 3
local ROW_H = Theme.ref(344) -- + the 2 px rule: reviews 346 px apart

local ReviewsPage = {}
ReviewsPage.__index = ReviewsPage

-- filter: "all" (default) | "good" | "fair" | "poor"
function ReviewsPage:new(host, book, filter)
    return setmetatable({ host = host, book = book, filter = filter or "all", results = {}, page = 1,
        page_count = 1 }, self)
end

function ReviewsPage:pageCount() return self.page_count end
function ReviewsPage:setPage(page) self.page = page end

function ReviewsPage:onShow(shell)
    self.shell = shell
    if not self.results[self.filter] and not self.loading then self:load() end
end

local function filter_for(key)
    for _i, filter in ipairs(FILTERS) do
        if filter.key == key then return filter end
    end
    return FILTERS[1]
end

function ReviewsPage:load(reload)
    local key = self.filter
    if reload then self.results[key] = nil end
    self.loading, self.error = true, nil
    self.host:loadAppBookReviews(self.book.bookId or self.book.book_id, filter_for(key).list_type,
        function(result, err)
            self.loading = false
            if result then self.results[key] = result else self.error = err or true end
            if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
        end)
end

function ReviewsPage:choose(key)
    if key == self.filter then return end
    self.filter, self.page = key, 1
    if not self.results[key] then self:load() end
    if self.shell then self.shell:refresh("ui") end
end

function ReviewsPage:bottomExtra()
    return W.tappable(W.icon("refresh", 34), function()
        self:load(true)
        if self.shell then self.shell:refresh("ui") end
    end)
end

-- Four equal boxes, 78 px high with rounded corners; the active one black.
function ReviewsPage:filterRow(inner)
    local gap = px(Theme.ref(12))
    local box_w = math.floor((inner - 3 * gap) / 4)
    local row = HorizontalGroup:new{ align = "center" }
    for index, filter in ipairs(FILTERS) do
        local active = filter.key == self.filter
        local border = px(Theme.border)
        if index > 1 then row[#row + 1] = W.hspace(Theme.ref(12)) end
        row[#row + 1] = W.tappable(FrameContainer:new{
            bordersize = border, radius = px(Theme.ref(12)), padding = 0, margin = 0,
            background = active and Theme.black or Theme.white,
            CenterContainer:new{
                dimen = Geom:new{ w = box_w - 2 * border, h = px(Theme.ref(78)) - 2 * border },
                W.text(_(filter.label), Theme.ref(28), { bold = true, color = active and Theme.white or Theme.black }),
            },
        }, function() self:choose(filter.key) end)
    end
    return row
end

local function review_row(width, review, callback)
    local date = BookReviews.format_date(review.create_time):gsub("-", "/")
    local header = W.spread(width,
        TW.author(review.author, ThoughtsModel.initial(review.author), math.floor(width * 0.6),
            { avatar = Theme.ref(58), size = Theme.ref(33) }),
        W.text(date, Theme.ref(22), { color = Theme.gray }))
    header.overlap_offset = { 0, px(Theme.ref(34)) }
    local text = TW.clippedText(review.content, width, Theme.ref(36), 2)
    text.overlap_offset = { 0, px(Theme.ref(99)) }
    -- 💬 at 63 % of the width, ♡ at 82 %, as in the video.
    local comment_x, heart_x = math.floor(width * 0.627), math.floor(width * 0.814)
    local footer = HorizontalGroup:new{
        align = "center",
        HorizontalSpan:new{ width = comment_x },
        LeftContainer:new{ dimen = Geom:new{ w = heart_x - comment_x, h = px(Theme.ref(36)) },
            TW.counter("comment", review.comments, 20) },
        TW.counter("heart", review.likes, 21),
    }
    footer.overlap_offset = { 0, px(Theme.ref(277)) }
    return W.tappable(VerticalGroup:new{
        align = "left",
        OverlapGroup:new{ dimen = Geom:new{ w = width, h = px(ROW_H) }, allow_mirroring = false, header, text, footer },
        W.hline(width, Theme.light),
    }, callback)
end

function ReviewsPage:render(width, height)
    local inner = width - 2 * px(Theme.margin)
    local header = VerticalGroup:new{
        align = "left",
        W.vspace(Theme.ref(30)),
        W.text(_("Book reviews"), Theme.font_page_title, { bold = true }),
        W.vspace(Theme.ref(24)),
        self:filterRow(inner),
        W.vspace(Theme.ref(67)),
    }
    local body = VerticalGroup:new{ align = "left", header }
    local result = self.results[self.filter]
    local items = result and result.items or {}
    if #items == 0 then
        local message = (self.loading or not (result or self.error)) and _("Loading…")
            or self.error and _("Could not load book reviews") or _("No book reviews yet")
        self.page, self.page_count = 1, 1
        body[#body + 1] = W.text(message, Theme.font_body, { color = Theme.gray, max_width = inner })
    else
        local row_h = px(ROW_H) + px(1)
        local per_page = math.max(1, math.min(PER_PAGE, math.floor((height - header:getSize().h) / row_h)))
        self.page_count = math.max(1, math.ceil(#items / per_page))
        self.page = math.max(1, math.min(self.page, self.page_count))
        for index = (self.page - 1) * per_page + 1, math.min(#items, self.page * per_page) do
            local review = items[index]
            body[#body + 1] = review_row(inner, review, function() self.host:showBookReviewDetail(self.book, review) end)
        end
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return ReviewsPage
