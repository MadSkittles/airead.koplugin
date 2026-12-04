--[[--
本章书友想法 (reference style secondary page): 刷新 / 隐藏书友想法 / 热门划线 text
buttons and four bordered cards per page, one per passage that has friend thoughts
("书友想法 · 24　584-652" plus the passage). Tap a card for the thoughts under it.

host: loadChapterThoughts(view), friendThoughtsShown(), toggleFriendThoughts(shell),
      showHotHighlights(shell), openRangeThoughts(shell, card)
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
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
local CARDS_PER_PAGE = 4
local CARD_GAP = 14 -- design units

local ChapterThoughtsPage = {}
ChapterThoughtsPage.__index = ChapterThoughtsPage

function ChapterThoughtsPage:new(host)
    return setmetatable({ host = host, page = 1, page_count = 1 }, self)
end

function ChapterThoughtsPage:pageCount() return self.page_count end
function ChapterThoughtsPage:setPage(page) self.page = page end

function ChapterThoughtsPage:onShow(shell)
    self.shell = shell
    if self.cards == nil and not self.loading then self:reload() end
end

function ChapterThoughtsPage:reload()
    self.loading = true
    self.host:loadChapterThoughts(self)
end

--- Called by the host with the cards, or with an error message.
function ChapterThoughtsPage:setCards(cards, err)
    self.loading = false
    self.cards, self.error = cards or {}, err
    self.page = 1
    if self.shell then self.shell:refresh() end
end

local function message(text, width)
    return VerticalGroup:new{
        align = "left",
        W.vspace(30),
        W.text(text, Theme.font_body, { color = Theme.gray, max_width = width }),
    }
end

function ChapterThoughtsPage:render(width, height)
    local inner = width - 2 * px(Theme.margin)
    local column = math.floor(inner / 3)
    local function action(label, callback)
        return CenterContainer:new{
            dimen = Geom:new{ w = column, h = px(44) },
            W.tappable(W.text(label, Theme.font_body), callback),
        }
    end
    local shown = self.host:friendThoughtsShown()
    local header = VerticalGroup:new{
        align = "left",
        W.vspace(18),
        W.text(_("Chapter friend thoughts"), Theme.font_title, { bold = true, max_width = inner }),
        W.vspace(6),
        HorizontalGroup:new{
            align = "center",
            action(_("Refresh"), function()
                self:reload()
                if self.shell then self.shell:refresh() end
            end),
            action(shown and _("Hide underlines in this book") or _("Show underlines in this book"), function()
                self.host:toggleFriendThoughts(self.shell)
            end),
            action(_("Popular highlights"), function() self.host:showHotHighlights(self.shell) end),
        },
        W.vspace(8),
    }
    local body = VerticalGroup:new{ align = "left", header }
    if self.loading or self.cards == nil then
        body[#body + 1] = message(_("Loading…"), inner)
    elseif self.error then
        body[#body + 1] = message(self.error, inner)
    elseif #self.cards == 0 then
        body[#body + 1] = message(_("No friend thoughts in this chapter yet"), inner)
    else
        local gap = px(CARD_GAP)
        local available = height - header:getSize().h - px(12)
        local card_h = math.floor((available - (CARDS_PER_PAGE - 1) * gap) / CARDS_PER_PAGE)
        local slice, page, count = ShelfModel.page(self.cards, self.page, CARDS_PER_PAGE)
        self.page, self.page_count = page, count
        local card_inner = TW.cardInner(inner)
        for index, card in ipairs(slice) do
            if index > 1 then body[#body + 1] = W.vspace(CARD_GAP) end
            local content = VerticalGroup:new{
                align = "left",
                W.text(T(_("Friend thoughts · %1"), card.count) .. "　" .. tostring(card.range), Theme.font_sub,
                    { max_width = card_inner }),
                W.vspace(8),
                TW.clippedText(card.passage, card_inner, Theme.font_body, 2),
            }
            body[#body + 1] = TW.card(inner, card_h, content, function()
                self.host:openRangeThoughts(self.shell, card)
            end)
        end
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return ChapterThoughtsPage
