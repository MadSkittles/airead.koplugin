--[[--
Widgets shared by the friend-thought pages (closed-source 书友想法 / 热门划线 style):
square initial avatars, ♡ / 💬 counters, thin-bordered cards, thought rows and comment rows.
Records come from airead.lib.app.thoughts_model.
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local TextBoxWidget = require("ui/widget/textboxwidget")
local LeftContainer = require("ui/widget/container/leftcontainer")
local TopContainer = require("ui/widget/container/topcontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local px = Theme.px
local TW = {}

--- Text box of at most `lines` lines (ellipsis when longer).
-- opts: { color, bold, line_height (TextBoxWidget's, default 0.3) }
function TW.clippedText(text, width, size, lines, opts)
    opts = opts or {}
    local face = Theme.face(size)
    local widget = TextBoxWidget:new{
        text = text or "", face = face, width = width, fgcolor = opts.color, bold = opts.bold,
        line_height = opts.line_height,
    }
    local max_h = lines * widget.line_height_px
    if widget:getSize().h > max_h then
        widget:free()
        widget = TextBoxWidget:new{
            text = text or "", face = face, width = width, fgcolor = opts.color, bold = opts.bold,
            line_height = opts.line_height, height = max_h, height_overflow_show_ellipsis = true,
        }
    end
    return widget
end

--- Square avatar with the first character of the name.
function TW.avatar(initial, size)
    local side = px(size or 24)
    local letter = size and size >= 30 and Theme.font_sub or Theme.font_sub - 1
    return FrameContainer:new{
        bordersize = math.max(1, px(1)), padding = 0, margin = 0,
        CenterContainer:new{ dimen = Geom:new{ w = side, h = side }, W.text(initial or "?", letter) },
    }
end

--- Avatar followed by the bold name. opts: { avatar = size, size = name font size }
function TW.author(name, initial, max_width, opts)
    opts = opts or {}
    return HorizontalGroup:new{
        align = "center",
        TW.avatar(initial, opts.avatar),
        W.hspace(opts.avatar and 11 or 10),
        W.text(name or "", opts.size or Theme.font_body - 1, { bold = true, max_width = max_width }),
    }
end

--- "♡ 31" style counter. size: icon size in design units.
function TW.counter(icon, count, size)
    return HorizontalGroup:new{
        align = "center",
        W.icon(icon, size or 18),
        W.hspace(size and 7 or 5),
        W.text(tostring(count or 0), Theme.font_sub),
    }
end

--- Thin-bordered card of a fixed size (content aligned to the top).
-- opts: { pad (px, default 12 units), center (content vertically centred) }
function TW.card(width, height, content, callback, opts)
    opts = opts or {}
    local border = math.max(1, px(1))
    local padding = opts.pad or px(12)
    local inner_h = math.max(0, height - 2 * (border + padding))
    local frame = FrameContainer:new{
        bordersize = border, padding = padding, margin = 0, background = Theme.white,
        (opts.center and CenterContainer or TopContainer):new{
            dimen = Geom:new{ w = width - 2 * (border + padding), h = inner_h }, content,
        },
    }
    return W.tappable(frame, callback)
end

--- Inner width of a TW.card of `width` (pad: as in TW.card).
function TW.cardInner(width, pad)
    return width - 2 * (math.max(1, px(1)) + (pad or px(12)))
end

--- One thought (closed-source 书友想法 list): avatar + name, a one-line preview, then the
-- date with ♡ and 💬 counts in fixed columns (63% / 82% of the width); separator below.
function TW.thoughtRow(width, item, callback)
    local footer_h = px(30)
    local heart_x, comment_x = math.floor(width * 0.63), math.floor(width * 0.824)
    local footer = HorizontalGroup:new{
        align = "center",
        LeftContainer:new{ dimen = Geom:new{ w = heart_x, h = footer_h },
            W.text(item.date or "", Theme.font_sub - 1.5) },
        LeftContainer:new{ dimen = Geom:new{ w = comment_x - heart_x, h = footer_h },
            TW.counter("heart", item.likes, 21) },
        TW.counter("comment", item.comments, 19),
    }
    -- Measured on the closed-source comment screenshot: 58 px avatar box, 35 px preview, rows 213 px.
    local row = VerticalGroup:new{
        align = "left",
        W.vspace(Theme.ref(11)),
        TW.author(item.author, item.initial, width - px(48), { avatar = Theme.ref(54), size = Theme.font_body }),
        W.vspace(Theme.ref(8)),
        W.text(item.preview or "", Theme.ref(35), { max_width = width }),
        W.vspace(Theme.ref(20)),
        footer,
        W.vspace(Theme.ref(11)),
        W.hline(width, Theme.light),
    }
    return W.tappable(row, callback)
end

--- One comment: avatar + name with the date on the right, up to three lines of text.
-- Closed-source 1.0.0 (想法详情): 58 px avatar, bold 33 px name, the gray date with ♡ and
-- count 50 px before the right edge, three lines of 33 px text, a rule.
function TW.commentRow(width, comment)
    local right = HorizontalGroup:new{
        align = "center",
        W.text(comment.date or "", Theme.ref(22), { color = Theme.gray }),
        W.hspace(Theme.ref(2)),
        W.icon("heart", 21),
        W.hspace(Theme.ref(12)),
        W.text(tostring(comment.likes or 0), Theme.ref(30)),
        W.hspace(Theme.ref(49)),
    }
    return VerticalGroup:new{
        align = "left",
        W.vspace(Theme.ref(22)),
        W.spread(width, TW.author(comment.author, comment.initial, math.floor(width * 0.5),
            { avatar = Theme.ref(58), size = Theme.ref(33) }), right),
        W.vspace(Theme.ref(22)),
        TW.clippedText(comment.content, width, Theme.ref(33), 3, { line_height = 0.24 }),
        W.vspace(Theme.ref(21)),
        W.hline(width, Theme.light),
    }
end

return TW
