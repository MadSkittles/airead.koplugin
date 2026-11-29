--[[--
微信文章 (closed-source style, 1.0.0 video frames z20 right and z21 left): a two-part tab bar at
the top (文章收藏 | 微信浮窗文章, the selected part black with white text), then one entry per
article: the bold title on one line and, below it in gray, 「公众号 · 微信收藏」 or
「公众号 · 微信浮窗」. No rules between entries. The bottom bar has ←, ⟳ and the page pill;
turning to the last page loads the next part of the list. Tap an article to read it.

Data comes from the e-ink protocol (airead.lib.app.articles_model); the page needs the
墨水屏客户端授权.

host: loadAppArticles(kind, state, callback(state, err)), openAppArticle(row, kind)
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local LeftContainer = require("ui/widget/container/leftcontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local ArticlesModel = require("airead.lib.app.articles_model")
local PluginUtil = require("airead.lib.plugin_util")
local ShelfModel = require("airead.lib.app.shelf_model")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local _ = PluginUtil.tr
local px = Theme.px

-- Measured on the frames (px on the 1072 x 1448 screen): the tab bar 33 px from the top and
-- 78 px high; the first title centred 73 px below it; title -> source 94 px, entry to entry
-- 167 px; titles end ~830 px in.
local TAB_TOP, TAB_H = Theme.ref(33), Theme.ref(78)
local TITLE_SIZE, SOURCE_SIZE, TAB_SIZE = Theme.ref(34), Theme.ref(26), Theme.ref(27)
local FIRST_GAP = Theme.ref(50)    -- tab bar -> first title
local SOURCE_GAP = Theme.ref(52)   -- title -> source line
local ENTRY_GAP = Theme.ref(32)    -- source line -> next title
local TITLE_SHARE = 0.84           -- of the content width

local ArticlesPage = {}
ArticlesPage.__index = ArticlesPage

function ArticlesPage:new(host, kind)
    return setmetatable({
        host = host, kind = kind or ArticlesModel.FAVORITES, page = 1, page_count = 1, per_page = 7,
        lists = {}, loading = {}, errors = {},
    }, self)
end

function ArticlesPage:onShow(shell)
    self.shell = shell
    if not self.lists[self.kind] and not self.loading[self.kind] then self:load(false) end
end

function ArticlesPage:refresh()
    if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
end

--- Load the list from the start (more = false) or its next part (more = true).
function ArticlesPage:load(more)
    local kind = self.kind
    if self.loading[kind] then return end
    local state = more and self.lists[kind] or nil
    if more and not (state and state.more) then return end
    -- The first load of the second list reuses the first one's showWx (one /config read).
    local other = self.lists[kind == ArticlesModel.FAVORITES and ArticlesModel.FLOATING or ArticlesModel.FAVORITES]
    if not more and not self.lists[kind] and other and other.show_wx ~= nil then
        state = { rows = {}, show_wx = other.show_wx }
    end
    self.loading[kind], self.errors[kind] = true, nil
    self:fetch(kind, state, function(result, err)
        self.loading[kind] = nil
        if result then
            self.lists[kind] = result
        else
            self.errors[kind] = err or _("Failed to load")
            -- ⟳ failed while the list is shown: say so (the list itself stays).
            local shown = self.lists[kind]
            if not more and shown and #shown.rows > 0 then W.toast(self.errors[kind]) end
        end
        if not more and self.kind == kind then self.page = 1 end
        self:refresh()
    end)
end

-- Hooks (airead/ui/app/mp_account_page.lua overrides them for one 公众号's articles).
function ArticlesPage:fetch(kind, state, callback)
    self.host:loadAppArticles(kind, state, callback)
end

function ArticlesPage:open(row)
    self.host:openAppArticle(row, self.kind)
end

-- The gray line under a title: 「公众号 · 微信收藏」 / 「公众号 · 微信浮窗」.
function ArticlesPage:sourceLine(row)
    local source = self.kind == ArticlesModel.FAVORITES and _("WeChat favorites") or _("WeChat floating window")
    return (row.account ~= "" and row.account or _("Official account")) .. " · " .. source
end

function ArticlesPage:header(inner)
    return VerticalGroup:new{
        align = "left",
        W.vspace(TAB_TOP),
        self:tabBar(inner),
        W.vspace(FIRST_GAP),
    }
end

function ArticlesPage:switchKind(kind)
    if kind == self.kind then return end
    self.kind, self.page = kind, 1
    if not self.lists[kind] and not self.loading[kind] then self:load(false) end
    if self.shell then self.shell:refresh("ui") end
end

function ArticlesPage:rows()
    local list = self.lists[self.kind]
    return list and list.rows or {}
end

function ArticlesPage:pageCount()
    return self.page_count
end

function ArticlesPage:setPage(page)
    self.page = page
    -- The last page reached: fetch the next part of the list (it extends the page count).
    if page >= self.page_count then self:load(true) end
end

function ArticlesPage:bottomExtra()
    return W.tappable(W.icon("refresh", 34), function()
        self:load(false)
        self:refresh()
    end)
end

-- 文章收藏 | 微信浮窗文章: two equal parts in one black frame; the selected part is filled.
function ArticlesPage:tabBar(width)
    local border = px(Theme.border)
    local h = px(TAB_H) - 2 * border
    local half = math.floor((width - 2 * border) / 2)
    local row = HorizontalGroup:new{ align = "center" }
    for index, item in ipairs({
        { kind = ArticlesModel.FAVORITES, label = _("Article collection") },
        { kind = ArticlesModel.FLOATING, label = _("WeChat floating articles") },
    }) do
        local selected = item.kind == self.kind
        row[#row + 1] = W.tappable(FrameContainer:new{
            bordersize = 0, padding = 0, margin = 0,
            background = selected and Theme.black or Theme.white,
            CenterContainer:new{
                dimen = Geom:new{ w = index == 1 and half or (width - 2 * border - half), h = h },
                W.text(item.label, TAB_SIZE, { bold = true, color = selected and Theme.white or Theme.black,
                    max_width = half - px(8) }),
            },
        }, function() self:switchKind(item.kind) end)
    end
    return FrameContainer:new{
        bordersize = border, color = Theme.black, padding = 0, margin = 0, background = Theme.white,
        row,
    }
end

function ArticlesPage:entry(row, width)
    local group = VerticalGroup:new{
        align = "left",
        W.text(row.title ~= "" and row.title or _("Article"), TITLE_SIZE, { bold = true,
            max_width = math.floor(width * TITLE_SHARE) }),
        W.vspace(SOURCE_GAP),
        W.text(self:sourceLine(row), SOURCE_SIZE, { color = Theme.gray, max_width = width }),
    }
    -- The whole entry (full width) opens the article.
    return W.tappable(LeftContainer:new{
        dimen = Geom:new{ w = width, h = group:getSize().h },
        group,
    }, function() self:open(row) end)
end

function ArticlesPage:render(width, height)
    local inner = width - 2 * px(Theme.margin)
    -- Measured apart: a VerticalGroup keeps its first measured layout, entries come later.
    local header = self:header(inner)
    local header_h = header:getSize().h
    local body = VerticalGroup:new{ align = "left", header }
    local rows = self:rows()
    local list = self.lists[self.kind]
    local function note(text)
        body[#body + 1] = W.text(text, SOURCE_SIZE + 2, { color = Theme.gray, max_width = inner })
    end
    if #rows == 0 then
        self.page, self.page_count = 1, 1
        note(self.loading[self.kind] and _("Loading…") or self.errors[self.kind]
            or list and _("No articles yet") or _("Loading…"))
    else
        -- Entries per page from the measured pitch (7 on the 1072 x 1448 screen).
        local probe = self:entry(rows[1], inner)
        local pitch = probe:getSize().h + px(ENTRY_GAP)
        probe:free()
        local available = height - header_h - px(8)
        self.per_page = math.max(1, math.floor((available + px(ENTRY_GAP)) / pitch))
        local loaded = math.ceil(#rows / self.per_page)
        -- One more page while the service has more: turning to it loads the next part.
        self.page_count = loaded + ((list and list.more) and 1 or 0)
        self.page = math.max(1, math.min(self.page, self.page_count))
        if self.page > loaded then
            note(self.errors[self.kind] or _("Loading…"))
        else
            local slice = ShelfModel.page(rows, self.page, self.per_page)
            for index, row in ipairs(slice) do
                if index > 1 then body[#body + 1] = W.vspace(ENTRY_GAP) end
                body[#body + 1] = self:entry(row, inner)
            end
        end
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return ArticlesPage
