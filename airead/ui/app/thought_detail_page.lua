--[[--
想法详情 (closed-source style): author, the thought (three lines; tap for the full text),
the quoted passage, the book (cover, title), the date, the 评论 N | 赞 N tabs, then the
comments, paged. After "←" the bottom bar has 定位原文, ♡ N and 💬. Sizes from the
closed-source video (1.0.0).

item = airead.lib.app.thoughts_model item (shown until the detail is loaded);
host: loadThoughtDetail(view), showThoughtFullText(text)
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local LeftContainer = require("ui/widget/container/leftcontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local PluginUtil = require("airead.lib.plugin_util")
local Theme = require("airead.ui.app.theme")
local B = require("airead.ui.app.book_widgets")
local TW = require("airead.ui.app.thought_widgets")
local W = require("airead.ui.app.widgets")

local _ = PluginUtil.tr
local T = PluginUtil.T
local px = Theme.px
local CONTENT_LINES = 3
local COVER_W, COVER_H = Theme.ref(49), Theme.ref(60)

local ThoughtDetailPage = {}
ThoughtDetailPage.__index = ThoughtDetailPage

function ThoughtDetailPage:new(host, item)
    return setmetatable({ host = host, item = item, page = 1, page_count = 1 }, self)
end

function ThoughtDetailPage:pageCount() return self.page_count end
function ThoughtDetailPage:setPage(page) self.page = page end

function ThoughtDetailPage:onShow(shell)
    self.shell = shell
    if not self.detail and not self.loading then
        self.loading = true
        self.host:loadThoughtDetail(self)
    end
end

--- Called by the host with the airead.lib.app.thoughts_model detail (or an error).
function ThoughtDetailPage:setDetail(detail, err)
    self.loading = false
    self.detail, self.error = detail, err
    if self.shell then self.shell:refresh() end
end

-- 定位原文 (compass), ♡ N in a fixed 222 px slot, then 💬 (write a comment).
function ThoughtDetailPage:bottomLeft()
    local detail, item = self.detail or {}, self.item or {}
    local h = px(Theme.nav_h)
    return HorizontalGroup:new{
        align = "center",
        W.tappable(CenterContainer:new{ dimen = Geom:new{ w = px(Theme.ref(124)), h = h }, W.icon("compass", 27) },
            function() self.host:jumpToThoughtPassage(self.shell, self) end),
        LeftContainer:new{
            dimen = Geom:new{ w = px(Theme.ref(222)), h = h },
            W.tappable(TW.counter(detail.liked and "heart-filled" or "heart", detail.likes or item.likes, 21),
                function() self.host:toggleThoughtLike(self) end),
        },
        W.tappable(W.icon("comment", 26), function() self.host:promptThoughtComment(self) end),
    }
end

-- The book: its cover when cached (requested otherwise), the bold title and the author.
function ThoughtDetailPage:bookRow(inner, detail)
    local book = { bookId = detail.book_id, cover = detail.book_cover }
    local cover_w, cover_h = px(COVER_W), px(COVER_H)
    local cover = detail.book_cover and B.coverImage(self.host:appCoverPath(book), cover_w, cover_h)
    if not cover and detail.book_cover and not self.cover_requested then
        self.cover_requested = true
        self.host:loadAppCovers({ book }, function()
            if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
        end)
    end
    local texts = VerticalGroup:new{
        align = "left",
        W.text(detail.book_title, Theme.ref(31), { bold = true, max_width = inner - cover_w - px(Theme.ref(19)) }),
    }
    if detail.book_author and detail.book_author ~= "" then
        texts[#texts + 1] = W.text(detail.book_author, Theme.ref(24), { max_width = inner - cover_w - px(Theme.ref(19)) })
    end
    return HorizontalGroup:new{
        align = "center",
        cover or B.placeholderCover("", cover_w, cover_h, 8, { color = Theme.light }),
        W.hspace(Theme.ref(19)),
        texts,
    }
end

function ThoughtDetailPage:topBlock(inner)
    local detail, item = self.detail or {}, self.item or {}
    local content = detail.content or item.content or ""
    local block = VerticalGroup:new{
        align = "left",
        W.vspace(Theme.ref(29)),
        TW.author(detail.author or item.author, detail.initial or item.initial, inner - px(40),
            { avatar = Theme.ref(58), size = Theme.ref(33) }),
        W.vspace(Theme.ref(13)),
        W.tappable(TW.clippedText(content, inner, Theme.ref(37), CONTENT_LINES, { line_height = 0.27 }), function()
            self.host:showThoughtFullText(content)
        end),
        W.vspace(Theme.ref(24)),
    }
    local passage = detail.passage or item.passage
    if passage and passage ~= "" then
        block[#block + 1] = TW.clippedText("「" .. passage .. "」", inner, Theme.ref(29), 2, { line_height = 0.33 })
        block[#block + 1] = W.vspace(Theme.ref(28))
    end
    if detail.book_title and detail.book_title ~= "" then
        block[#block + 1] = self:bookRow(inner, detail)
        block[#block + 1] = W.vspace(Theme.ref(19))
    end
    block[#block + 1] = W.text(T(_("Posted on %1"), detail.date or item.date or ""), Theme.ref(24))
    block[#block + 1] = W.vspace(Theme.ref(38))
    -- Two equal tabs; the underline is black under 评论 and light under 赞.
    local half = math.floor(inner / 2)
    block[#block + 1] = HorizontalGroup:new{
        align = "center",
        CenterContainer:new{ dimen = Geom:new{ w = half, h = px(Theme.ref(41)) },
            W.text(T(_("Comments %1"), detail.comments_count or item.comments or 0), Theme.ref(30)) },
        CenterContainer:new{ dimen = Geom:new{ w = inner - half, h = px(Theme.ref(41)) },
            W.text(T(_("Likes %1"), detail.likes or item.likes or 0), Theme.ref(30)) },
    }
    block[#block + 1] = W.vspace(Theme.ref(24))
    block[#block + 1] = HorizontalGroup:new{
        W.hline(half, Theme.black, px(Theme.ref(5))),
        W.hline(inner - half, Theme.light, px(Theme.ref(5))),
    }
    return block
end

function ThoughtDetailPage:render(width, height)
    local inner = width - 2 * px(Theme.margin)
    -- Lay out pages: the first page starts with the thought, the rest hold comments only.
    local pages, current, used = {}, {}, 0
    local top = self:topBlock(inner)
    local capacity = height - top:getSize().h
    local comments = self.detail and self.detail.comments or {}
    for _i, comment in ipairs(comments) do
        local row = TW.commentRow(inner, comment)
        local row_h = row:getSize().h
        if #current > 0 and used + row_h > capacity then
            pages[#pages + 1] = current
            current, used, capacity = {}, 0, height
        end
        current[#current + 1] = row
        used = used + row_h
    end
    pages[#pages + 1] = current
    self.page_count = #pages
    self.page = math.max(1, math.min(self.page, self.page_count))
    local body = VerticalGroup:new{ align = "left" }
    if self.page == 1 then body[#body + 1] = top end
    for _i, row in ipairs(pages[self.page]) do body[#body + 1] = row end
    if self.page == 1 and #comments == 0 then
        body[#body + 1] = W.vspace(16)
        local status = self.loading and _("Loading…") or self.error or _("No comments yet")
        body[#body + 1] = W.text(status, Theme.font_sub, { color = Theme.gray, max_width = inner })
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return ThoughtDetailPage
