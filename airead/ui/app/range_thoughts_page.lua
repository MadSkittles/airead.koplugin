--[[--
书友想法 under one passage (closed-source style): the quoted passage, "书友想法 · N" with
划线 on the right, and thought rows (avatar, name, one-line preview, date, ♡ / 💬), paged.
Reaching the last page loads more thoughts when the server has more. Tap a row for the
thought detail; the bottom bar's 写想法 icon writes a thought on the passage.

card = airead.lib.app.thoughts_model chapter card; host: loadMoreRangeThoughts(view),
openThoughtDetail(shell, item), underlineWeReadPassage(card), writeWeReadThoughtOnPassage(card)
]]

local HorizontalGroup = require("ui/widget/horizontalgroup")
local VerticalGroup = require("ui/widget/verticalgroup")
local ShelfModel = require("airead.lib.app.shelf_model")
local PluginUtil = require("airead.lib.plugin_util")
local Theme = require("airead.ui.app.theme")
local TW = require("airead.ui.app.thought_widgets")
local W = require("airead.ui.app.widgets")

local _ = PluginUtil.tr
local T = PluginUtil.T
local px = Theme.px

local RangeThoughtsPage = {}
RangeThoughtsPage.__index = RangeThoughtsPage

function RangeThoughtsPage:new(host, card)
    return setmetatable({ host = host, card = card, page = 1, page_count = 1 }, self)
end

function RangeThoughtsPage:pageCount() return self.page_count end

function RangeThoughtsPage:setPage(page)
    self.page = page
    if page >= self.page_count and self.card.has_more and not self.loading_more then
        self.loading_more = true
        self.host:loadMoreRangeThoughts(self)
    end
end

function RangeThoughtsPage:onShow(shell) self.shell = shell end

--- 写想法 icon left of the page pill.
function RangeThoughtsPage:bottomExtra(_shell)
    return W.tappable(W.icon("note", 29.6), function() self.host:writeWeReadThoughtOnPassage(self.card) end)
end

--- Called by the host after more thoughts were appended to the card.
function RangeThoughtsPage:moreLoaded()
    self.loading_more = false
    if self.shell then self.shell:refresh() end
end

function RangeThoughtsPage:render(width, height)
    local inner = width - 2 * px(Theme.margin)
    local card = self.card
    local header = VerticalGroup:new{
        align = "left",
        W.vspace(16),
        TW.clippedText("「" .. (card.passage or "") .. "」", inner, Theme.ref(33), 2),
        W.vspace(Theme.ref(14)),
        W.spread(inner, W.text(T(_("Friend thoughts · %1"), card.count), Theme.ref(35), { bold = true }),
            HorizontalGroup:new{
                align = "center",
                W.tappable(W.text(_("Underline"), Theme.ref(33)), function() self.host:underlineWeReadPassage(card) end),
                W.hspace(27),
            },
            px(48)),
        W.vspace(Theme.ref(4)),
        W.hline(inner, Theme.light),
    }
    local body = VerticalGroup:new{ align = "left", header }
    local items = card.items or {}
    if #items > 0 then
        local sample = TW.thoughtRow(inner, items[1])
        -- Four per page, as in the closed-source video and README (fewer if they do not fit).
        local per_page = math.max(1, math.min(4, math.floor((height - header:getSize().h) / sample:getSize().h)))
        local slice, page, count = ShelfModel.page(items, self.page, per_page)
        self.page, self.page_count = page, count
        for _i, item in ipairs(slice) do
            body[#body + 1] = TW.thoughtRow(inner, item, function() self.host:openThoughtDetail(self.shell, item) end)
        end
    end
    if self.loading_more then
        body[#body + 1] = W.vspace(10)
        body[#body + 1] = W.text(_("Loading…"), Theme.font_sub, { color = Theme.gray })
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return RangeThoughtsPage
