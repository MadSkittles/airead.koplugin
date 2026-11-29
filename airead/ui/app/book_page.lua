--[[--
Book detail page of the App-style UI (secondary page, no bottom bar), a rounded card as
in the closed-source video (1.0.0): cover, title, author, 微信读书推荐值 with
推荐/一般/不行 bars and pills, reading count / access / word count, and "← 左滑开始阅读"
(swipe left or tap to read).
「⊕ 加入书架」 in the title row adds the book to the shelf (「✓ 已在书架」 once it is there).
Data: /web/book/info (read-only); 加入书架 writes through host:appAddToShelf.
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local LeftContainer = require("ui/widget/container/leftcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local TextBoxWidget = require("ui/widget/textboxwidget")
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

local BookPage = {}
BookPage.__index = BookPage

-- book: any book-like table with bookId (shelf entry, recommendation, list item)
function BookPage:new(host, book)
    return setmetatable({ host = host, book = book, show_pager = false, hide_bottom = true }, self)
end

function BookPage:onShow(shell)
    self.shell = shell
    if not self.info and not self.loading then
        self.loading = true
        UIManager:nextTick(function()
            self.host:loadAppBookInfo(self.book.bookId or self.book.book_id, function(info)
                self.loading = false
                self.info = info or {}
                self.failed = info == nil
                if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
            end)
        end)
    end
end

--- Book record for reading: list/shelf fields enriched with the fetched details.
function BookPage:bookRecord()
    local record = {}
    for key, value in pairs(self.book) do record[key] = value end
    for _i, key in ipairs({ "title", "author", "cover", "intro", "publisher", "isbn", "totalWords", "newRating",
        "newRatingCount", "format", "payType", "price", "category" }) do
        if self.info and self.info[key] ~= nil then record[key] = self.info[key] end
    end
    record.bookId = record.bookId or record.book_id
    return record
end

function BookPage:startReading()
    self.host:appStartReading(self:bookRecord())
end

function BookPage:addToShelf()
    if self.adding then return end
    self.adding = true
    self.host:appAddToShelf(self:bookRecord(), function(ok)
        self.adding = false
        self.added = self.added or ok
        if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
    end)
end

--- 「⊕ 加入书架」, or 「✓ 已在书架」 when the book is on the shelf.
function BookPage:shelfAction()
    if self.added or self.host:appBookOnShelf(self.book.bookId or self.book.book_id) then
        return W.iconText("check-circle", _("On bookshelf"), function() end)
    end
    return W.iconText("plus-circle", _("Add to bookshelf"), function() self:addToShelf() end)
end

function BookPage:onSwipe(direction)
    if direction == "west" then
        self:startReading()
        return true
    elseif direction == "east" then
        self.shell:pop()
        return true
    end
    return false
end

local function word_count_text(words)
    words = tonumber(words)
    if not words or words <= 0 then return "—" end
    if words >= 10000 then
        return (string.format("%.1f", words / 10000):gsub("%.0$", "")) .. _("10k words")
    end
    return tostring(words) .. _("words")
end

local function access_text(info)
    if info.free == 1 or info.free == true then return _("Free") end
    if info.paid == 1 or info.paid == true then return _("Purchased") end
    return _("Membership access")
end

local CARD_INSET = Theme.ref(25)   -- the page is a rounded card 25 px inside the screen
local CARD_RADIUS = Theme.ref(28)
local PAD = Theme.ref(52)          -- content inset from the card border
local CORNER = Theme.ref(26)       -- back circle / shelf action inset
local COVER_W, COVER_H = Theme.ref(360), Theme.ref(514)

local function info_cell(width, label, value)
    return VerticalGroup:new{
        align = "center",
        CenterContainer:new{ dimen = Geom:new{ w = width, h = px(Theme.ref(37)) }, W.text(label, Theme.ref(27)) },
        W.vspace(Theme.ref(16)),
        CenterContainer:new{
            dimen = Geom:new{ w = width, h = px(Theme.ref(55)) },
            W.text(value, Theme.ref(40), { bold = true, max_width = width - px(8) }),
        },
    }
end

-- Bold centred title on at most two lines.
local function title_box(text, width)
    local face = Theme.face(Theme.ref(44))
    local box = TextBoxWidget:new{ text = text, face = face, bold = true, width = width, alignment = "center" }
    local two_lines = 2 * box.line_height_px
    if box:getSize().h > two_lines then
        box:free()
        box = TextBoxWidget:new{ text = text, face = face, bold = true, width = width, alignment = "center",
            height = two_lines, height_overflow_show_ellipsis = true }
    end
    return box
end

--- 推荐值 block: the big value with the count on the left, the 推荐/一般/不行 bars on the
-- right, then one pill per level (opens the reviews).
function BookPage:ratingBlock(inner, info, book)
    local rating = StoreModel.rating_text(info.newRating) or StoreModel.rating_text(book.newRating)
    local detail = type(info.newRatingDetail) == "table" and info.newRatingDetail or {}
    local levels = { { _("Recommend"), detail.good }, { _("Average"), detail.fair }, { _("Poor"), detail.poor } }
    local left_w = px(Theme.ref(286))
    local group = VerticalGroup:new{
        align = "left",
        W.text(rating and T(_("WeRead recommendation %1"), rating) or _("Not rated yet"), Theme.ref(35),
            { bold = true, max_width = inner }),
        W.vspace(Theme.ref(29)),
        HorizontalGroup:new{
            align = "top",
            LeftContainer:new{
                dimen = Geom:new{ w = left_w, h = px(Theme.ref(123)) },
                VerticalGroup:new{
                    align = "left",
                    W.text(rating or "—", Theme.ref(56), { bold = true }),
                    W.vspace(Theme.ref(11)),
                    W.text(T(_("%1 ratings"), tonumber(info.newRatingCount) or 0), Theme.ref(26)),
                },
            },
            B.ratingBars(inner - left_w - px(Theme.ref(6)), levels),
        },
        W.vspace(Theme.ref(52)),
    }
    local gap = px(Theme.ref(17))
    local pill_w = math.floor((inner - 2 * gap) / 3)
    local pills = HorizontalGroup:new{ align = "center" }
    local filters = { "good", "fair", "poor" }
    for index, entry in ipairs(levels) do
        if index > 1 then pills[#pills + 1] = HorizontalSpan:new{ width = gap } end
        pills[#pills + 1] = W.pillButton(T("%1(%2)", entry[1], tonumber(entry[2]) or 0),
            function() self.host:showAppBookReviews(self:bookRecord(), filters[index], self.shell) end,
            { quiet = true, width = pill_w, height = Theme.ref(63), size = Theme.ref(32) })
    end
    group[#group + 1] = pills
    return group
end

-- Closed-source 1.0.0: a rounded card with the back circle in its corner, a big cover,
-- title, author, 推荐值 block, reading / access / word count and "← 左滑开始阅读".
function BookPage:render(width, height)
    local line = Theme.hairline()
    local card_w = width - 2 * px(CARD_INSET)
    local card_h = height - 2 * px(CARD_INSET)
    local inner = card_w - 2 * px(PAD)
    local info = self.info or {}
    local book = self.book
    local title = info.title or book.title or ""
    local cover = B.framedCover(self.host:appCoverPath(info.cover and info or book), px(COVER_W), px(COVER_H),
        title, Theme.ref(35), { color = Theme.light, bold = true, pad_top = Theme.ref(8) })

    local body = VerticalGroup:new{
        align = "center",
        W.vspace(Theme.ref(36)),
        cover,
        W.vspace(Theme.ref(31)),
        title_box(title, inner),
        W.vspace(Theme.ref(57)),
        W.text(info.author or book.author or "", Theme.ref(34), { max_width = inner }),
        W.vspace(Theme.ref(22)),
    }
    if self.loading then
        body[#body + 1] = CenterContainer:new{
            dimen = Geom:new{ w = inner, h = px(80) },
            W.text(_("Loading…"), Theme.font_body, { color = Theme.gray }),
        }
    else
        body[#body + 1] = self:ratingBlock(inner, info, book)
        body[#body + 1] = W.vspace(Theme.ref(49))
        local cell_w = math.floor((card_w - 2 * px(Theme.ref(26))) / 3)
        local readers = tonumber(book.reading_count or info.readingCount)
        body[#body + 1] = HorizontalGroup:new{
            align = "top",
            info_cell(cell_w, _("Readers"), readers and T(_("%1 people"), readers) or "—"),
            info_cell(cell_w, "∞", access_text(info)),
            info_cell(cell_w, _("Word count"), word_count_text(info.totalWords or info.wordCount)),
        }
    end

    local area_w, area_h = card_w - 2 * line, card_h - 2 * line
    local content = CenterContainer:new{ dimen = Geom:new{ w = area_w, h = body:getSize().h }, body }
    content.overlap_offset = { 0, 0 }
    local hint = W.tappable(CenterContainer:new{
        dimen = Geom:new{ w = area_w, h = px(Theme.ref(44)) },
        W.text(_("← Swipe left to start reading"), Theme.ref(32), { bold = true }),
    }, function() self:startReading() end)
    hint.overlap_offset = { 0, area_h - px(Theme.ref(79)) }
    local back = W.tappable(W.icon("back-circle", Theme.ref(51)), function() self.shell:pop() end)
    back.overlap_offset = { px(CORNER), px(CORNER) }
    local action = self:shelfAction()
    local action_size = action:getSize()
    action.overlap_offset = { area_w - px(CORNER) - action_size.w,
        px(CORNER) + math.floor((px(Theme.ref(51)) - action_size.h) / 2) }

    local card = FrameContainer:new{
        bordersize = line,
        color = Theme.light,
        radius = px(CARD_RADIUS),
        padding = 0,
        margin = 0,
        background = Theme.white,
        OverlapGroup:new{
            dimen = Geom:new{ w = area_w, h = area_h },
            allow_mirroring = false,
            content, hint, back, action,
        },
    }
    return VerticalGroup:new{
        align = "left",
        W.vspace(CARD_INSET),
        HorizontalGroup:new{ W.hspace(CARD_INSET), card },
    }
end

return BookPage
