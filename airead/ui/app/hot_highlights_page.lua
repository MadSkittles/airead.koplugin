--[[--
热门划线 (closed-source style): "热门划线 · 496", "已加载 20 处", then four bordered cards
per page ("第一篇 自卑与超越 · 3653 人划线" and the highlighted text), most people first.
The bottom bar has ⟳ to reload. Tap a card for the full text.

host: loadHotHighlights(view), showHighlightText(item)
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
-- Sizes from the closed-source video (1.0.0): 46 px title, cards 261 px high and 25 px
-- apart with the text 28 px in and centred.
local CARDS_PER_PAGE = 4
local CARD_GAP = Theme.ref(25)
local CARD_H = Theme.ref(261)
local CARD_PAD = Theme.ref(28)

local HotHighlightsPage = {}
HotHighlightsPage.__index = HotHighlightsPage

function HotHighlightsPage:new(host)
    return setmetatable({ host = host, page = 1, page_count = 1 }, self)
end

function HotHighlightsPage:pageCount() return self.page_count end
function HotHighlightsPage:setPage(page) self.page = page end

function HotHighlightsPage:onShow(shell)
    self.shell = shell
    if self.hot == nil and not self.loading then self:reload() end
end

function HotHighlightsPage:reload()
    self.loading = true
    self.host:loadHotHighlights(self)
end

--- Called by the host with airead.lib.app.thoughts_model.hot() data (or an error).
function HotHighlightsPage:setHot(hot, err)
    self.loading = false
    self.hot, self.error = hot or { total = 0, items = {} }, err
    self.page = 1
    if self.shell then self.shell:refresh() end
end

function HotHighlightsPage:bottomExtra()
    return W.tappable(W.icon("refresh", 34), function()
        self:reload()
        if self.shell then self.shell:refresh() end
    end)
end

function HotHighlightsPage:render(width, height)
    local inner = width - 2 * px(Theme.margin)
    local hot = self.hot or { total = 0, items = {} }
    local header = VerticalGroup:new{
        align = "left",
        W.vspace(Theme.ref(30)),
        W.text(T(_("Popular highlights · %1"), hot.total), Theme.font_page_title, { bold = true, max_width = inner }),
        W.vspace(Theme.ref(19)),
        W.text(T(_("%1 loaded"), #hot.items), Theme.font_sub),
        W.vspace(Theme.ref(8)),
    }
    local body = VerticalGroup:new{ align = "left", header }
    if self.loading or self.hot == nil or self.error or #hot.items == 0 then
        local text = (self.loading or self.hot == nil) and _("Loading…") or self.error or _("No popular highlights yet")
        body[#body + 1] = W.text(text, Theme.font_body, { color = Theme.gray, max_width = inner })
    else
        local gap = px(CARD_GAP)
        local available = height - header:getSize().h - px(12)
        local card_h = math.min(px(CARD_H), math.floor((available - (CARDS_PER_PAGE - 1) * gap) / CARDS_PER_PAGE))
        local slice, page, count = ShelfModel.page(hot.items, self.page, CARDS_PER_PAGE)
        self.page, self.page_count = page, count
        local card_inner = TW.cardInner(inner, px(CARD_PAD))
        for index, item in ipairs(slice) do
            if index > 1 then body[#body + 1] = W.vspace(CARD_GAP) end
            local label = item.chapter_title ~= "" and (item.chapter_title .. " · ") or ""
            local content = VerticalGroup:new{
                align = "left",
                W.text(label .. T(_("%1 people highlighted"), item.people), Theme.font_sub, { max_width = card_inner }),
                W.vspace(8),
                TW.clippedText(item.text, card_inner, Theme.font_body, 1),
            }
            body[#body + 1] = TW.card(inner, card_h, content, function() self.host:jumpToHotHighlight(self.shell, item) end,
                { pad = px(CARD_PAD), center = true })
        end
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return HotHighlightsPage
